import AppKit
@testable import Nekox
import SwiftUI
import XCTest

@MainActor
final class PictureSwipeTests: XCTestCase {
    private enum Phase: Int64 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128
    }

    private var time = ProcessInfo.processInfo.systemUptime

    private func event(
        _ x: CGFloat, _ y: CGFloat = 0, _ phase: Phase = .none, isMomentum: Bool = false, isPrecise: Bool = true, after: TimeInterval = 0.01,
        flags: CGEventFlags = []
    ) throws -> NSEvent {
        time += after
        let event = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: isPrecise ? .pixel : .line, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0
        ))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: isPrecise ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: isMomentum ? 2 : 0)
        event.timestamp = CGEventTimestamp(time * 1e9)
        event.flags = flags
        let result = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertEqual(result.timestamp, time, accuracy: 0.001)
        XCTAssertEqual(result.phase.isEmpty, phase == .none)
        XCTAssertEqual(result.momentumPhase.isEmpty, !isMomentum)
        XCTAssertEqual(result.hasPreciseScrollingDeltas, isPrecise)
        // The system turns it sideways with Shift.
        let isTurned = flags.contains(.maskShift)
        XCTAssertEqual(result.scrollingDeltaX, isTurned ? y : x)
        XCTAssertEqual(result.scrollingDeltaY, isTurned ? x : y)
        return result
    }

    /// The fingers move `steps` times by `x` and `y`, and go up `rest` seconds later.
    private func fingers(_ x: CGFloat, _ y: CGFloat = 0, steps: Int = 10, rest: TimeInterval = 0.01, end: Phase = .ended) throws -> [NSEvent] {
        try [event(0, 0, .mayBegin), event(x, y, .began)] + (1 ..< steps).map { _ in try event(x, y, .changed) } + [event(0, 0, end, after: rest)]
    }

    private func momentum(_ x: CGFloat, _ y: CGFloat = 0) throws -> [NSEvent] {
        try (0 ..< 40).map { _ in try event(x, y, isMomentum: true) }
    }

    private func png(_ width: Int, _ height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// Pictures "0", "1" and so on, the first one in view.
    private func makeModel(_ count: Int, from start: Date = Date(timeIntervalSince1970: 100), _ data: @escaping @Sendable (String) -> Data = { _ in Data() }) async throws -> PaneImagesModel {
        let images = (0 ..< count).map { PaneImage(id: "\($0)", name: "\($0).png", url: "", date: start.addingTimeInterval(Double(-$0))) }
        let model = PaneImagesModel(startedAt: Date(timeIntervalSince1970: 1000))
        model.connect(to: .init(images: { _ in images }, paneKey: { $0 }, data: { data($0.id) }))
        model.focus(paneKey: "h1:a")
        try await wait { model.images.count == count }
        return model
    }

    private func wait(_ isDone: () -> Bool) async throws {
        for _ in 0 ..< 300 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone())
    }

    private func makeSwipe(_ model: PaneImagesModel) -> PictureSwipe {
        let swipe = PictureSwipe(model)
        swipe.step = 1000
        swipe.reducesMotion = { false }
        return swipe
    }

    func testASwipeBringsOnePicture() async throws {
        let model = try await makeModel(5)
        let swipe = makeSwipe(model)
        try fingers(-30).dropLast().forEach(swipe.handle)
        XCTAssertEqual(swipe.offset, -300, "it goes with the fingers")
        XCTAssertEqual(model.selectedID, "0", "and stays until they let go")
        swipe.handle(try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "1", "fast enough")
        XCTAssertEqual(swipe.offset, 0)
        XCTAssertTrue(swipe.isSettling)
        try momentum(-60).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "1", "what rolls on brings no more")
        XCTAssertEqual(swipe.offset, 0)
        try fingers(-300).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "2", "one, however far")
        try fingers(30).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "1", "and back")
        try await wait { !swipe.isSettling }
    }

    func testAShortOrTakenBackSwipeSpringsBack() async throws {
        let model = try await makeModel(5)
        let swipe = makeSwipe(model)
        try fingers(-30, rest: 0.3).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "0", "slow and not far")
        XCTAssertTrue(swipe.isSettling)
        XCTAssertEqual(swipe.offset, 0)
        try fingers(-45, rest: 0.3).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "1", "slow, but far")
        try (fingers(-60).dropLast() + [event(20, 0, .changed, after: 0.1), event(20, 0, .changed), event(0, 0, .ended)]).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "1", "the fingers went back")
        try fingers(-60, end: .cancelled).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "1", "the system took it")
        XCTAssertEqual(swipe.offset, 0)
    }

    /// A flick can be over within a frame or three. `frames` is how far the fingers went in each.
    private func flick(_ frames: [CGFloat], every: TimeInterval = 0.01, rest: TimeInterval = 0.01, isAnnounced: Bool = true) throws -> [NSEvent] {
        // The fingers can lie there for a while before.
        let start = isAnnounced ? [try event(0, 0, .mayBegin)] : []
        let moves = try frames.enumerated().map { try event($1, 0, $0 == 0 ? .began : .changed, after: $0 == 0 ? 1 : every) }
        return start + moves + [try event(0, 0, .ended, after: rest)]
    }

    func testAShortFlickBringsAPicture() async throws {
        let model = try await makeModel(3)
        let swipe = makeSwipe(model)
        for frames: [CGFloat] in [[-30], [-3, -30], [-12, -12], [-30, -2], [-8, -8, -8], [-3, -25, -10], [-1, -1, -30]] {
            for isAnnounced in [true, false] {
                try (flick(frames, isAnnounced: isAnnounced) + momentum(-20)).forEach(swipe.handle)
                XCTAssertEqual(model.selectedID, "1", "\(frames)")
                try flick(frames.map { -$0 }, isAnnounced: isAnnounced).forEach(swipe.handle)
                XCTAssertEqual(model.selectedID, "0", "\(frames) back")
                XCTAssertEqual(swipe.offset, 0)
            }
        }
        for (frames, every, rest) in [([-30], 0.01, 0.3), ([-12], 0.01, 0.01), ([-8, -8, -8], 0.06, 0.01), ([-40, 30], 0.01, 0.01)] as [([CGFloat], Double, Double)] {
            try flick(frames, every: every, rest: rest).forEach(swipe.handle)
            XCTAssertEqual(model.selectedID, "0", "\(frames) is not enough")
            XCTAssertEqual(swipe.offset, 0)
        }
    }

    func testAGestureLeavesNothingToTheNextOne() async throws {
        let model = try await makeModel(5)
        let swipe = makeSwipe(model)
        var passed = 0
        swipe.onPass = { _ in passed += 1 }
        try fingers(-60).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "1")
        passed = 0
        // The rest of one that began somewhere else.
        for _ in 0 ..< 5 { swipe.handle(try event(-60, 0, .changed)) }
        XCTAssertEqual(swipe.offset, 0)
        swipe.handle(try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "1")
        XCTAssertEqual(passed, 6)
        try fingers(-60).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "2")
        passed = 0
        swipe.handle(try event(0, 0, .ended))
        try momentum(-60).forEach(swipe.handle)
        XCTAssertEqual(passed, 0, "one end more is no reason to move the new picture")

        // Nobody told the end of this one.
        try fingers(-30).dropLast().forEach(swipe.handle)
        XCTAssertEqual(swipe.offset, -300)
        swipe.handle(try event(0, 0, .mayBegin))
        XCTAssertEqual(swipe.offset, 0)
        XCTAssertEqual(model.selectedID, "2")
    }

    func testTheEndsHoldAgainst() async throws {
        let model = try await makeModel(2)
        let swipe = makeSwipe(model)
        try fingers(60).dropLast().forEach(swipe.handle)
        XCTAssertGreaterThan(swipe.offset, 50)
        XCTAssertLessThan(swipe.offset, 200, "of 600")
        swipe.handle(try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "0")
        try fingers(-60).forEach(swipe.handle)
        try fingers(-60).dropLast().forEach(swipe.handle)
        XCTAssertGreaterThan(swipe.offset, -200)
        swipe.handle(try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "1")
    }

    func testUpAndDownIsNoSwipe() async throws {
        let model = try await makeModel(5)
        let swipe = makeSwipe(model)
        var passed = 0
        swipe.onPass = { _ in passed += 1 }
        let events = try fingers(-12, -30) + momentum(-12, -30) + fingers(-28, -30)
        events.forEach(swipe.handle)
        XCTAssertEqual(passed, events.count, "all of it is for the picture")
        // It began up and down. Later it is no swipe any more.
        try (fingers(-1, -20, steps: 3).dropLast() + (0 ..< 20).map { _ in try event(-40, 0, .changed) } + [event(0, 0, .ended)]).forEach(swipe.handle)
        XCTAssertEqual(model.selectedID, "0")
        XCTAssertEqual(swipe.offset, 0)
    }

    func testAWheelBringsOnePictureForANotch() async throws {
        let model = try await makeModel(6)
        let swipe = makeSwipe(model)
        func turn(_ x: CGFloat, _ y: CGFloat, after: TimeInterval = 0.5, isPrecise: Bool = false, flags: CGEventFlags = []) throws -> String? {
            swipe.handle(try event(x, y, isPrecise: isPrecise, after: after, flags: flags))
            return model.selectedID
        }
        XCTAssertEqual(try turn(0, -1), "1")
        XCTAssertFalse(swipe.isSettling, "there is nothing to slide")
        XCTAssertEqual(try turn(0, -5), "2", "one for a notch")
        XCTAssertEqual(try turn(0, -5, after: 0.02), "2", "a spinning wheel is slowed down")
        XCTAssertEqual(try turn(0, -5, after: 0.2), "3")
        XCTAssertEqual(try turn(0, 1), "2")
        XCTAssertEqual(try turn(-1, 0), "3")
        XCTAssertEqual(try turn(0, -1, flags: .maskShift), "4")
        XCTAssertEqual(try turn(0, 1, flags: .maskShift), "3")
        XCTAssertEqual(try turn(0, -10, isPrecise: true), "3", "a wheel without notches")
        XCTAssertEqual(try turn(0, -10, after: 0.02, isPrecise: true), "3")
        XCTAssertEqual(try turn(0, -10, after: 0.02, isPrecise: true), "4")
        XCTAssertEqual(try turn(0, -1), "5")
        XCTAssertEqual(try turn(0, -1), "5", "that was the last one")
    }

    func testReducedMotionChangesAtOnce() async throws {
        let model = try await makeModel(3)
        let swipe = makeSwipe(model)
        swipe.reducesMotion = { true }
        try fingers(-30).dropLast().forEach(swipe.handle)
        XCTAssertEqual(swipe.offset, 0)
        swipe.handle(try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "1")
        XCTAssertFalse(swipe.isSettling)
    }

    // MARK: In full size

    private func skipIfTheScreenIsOff() throws {
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "A scroll view moves with the screen, and that is off.")
    }

    /// It has to be on a screen, or nothing scrolls in it. Nobody sees or hits it.
    private func makeWindow(width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        return window
    }

    private func open(_ model: PaneImagesModel, onDismiss: @escaping () -> Void = {}) async throws -> (window: NSWindow, zoom: () throws -> ImageZoomView) {
        let window = makeWindow(width: 848)
        window.contentView = NSHostingView(rootView: ImageViewerOverlay(model: model, onCopy: {}, onSave: {}, onDismiss: onDismiss))
        window.orderFrontRegardless()
        try await wait { (model.viewer as? ImageZoomView)?.documentView?.frame.width ?? 0 > 1 }
        return (window, { try XCTUnwrap(model.viewer as? ImageZoomView) })
    }

    private func zoomViews(in view: NSView) -> [ImageZoomView] {
        view.subviews.flatMap { ($0 as? ImageZoomView).map { [$0] } ?? zoomViews(in: $0) }
    }

    func testTheNextPictureIsBesideTheOneInView() async throws {
        let data = try png(1600, 1000)
        let model = try await makeModel(4) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        func places() -> [CGFloat] { zoomViews(in: content).map { $0.convert($0.bounds, to: content).minX.rounded() }.sorted() }
        try await wait { places() == [24, 872] }
        let next = try XCTUnwrap(zoomViews(in: content).first { $0 !== model.viewer })
        try await wait { next.documentView?.frame.width ?? 0 > 1 }
        XCTAssertEqual(next.magnification, try zoom().magnification, accuracy: 0.001)

        let current = try zoom()
        try fingers(-30).dropLast().forEach(current.scrollWheel)
        try await wait { places() == [-276, 572] }
        current.scrollWheel(with: try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "1")
        try await wait { places() == [-824, 24, 872] }
        XCTAssertTrue(try zoom() === next, "the view that came in is the one that stays")
    }

    func testCommandDuringASwipeLeavesNoPictureHalfway() async throws {
        let data = try png(1600, 1000)
        let model = try await makeModel(3) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        func places() -> [CGFloat] { zoomViews(in: content).map { $0.convert($0.bounds, to: content).minX.rounded() }.sorted() }
        try await wait { places() == [24, 872] }
        let view = try zoom()
        let size = view.magnification
        try fingers(-20, steps: 5).dropLast().forEach(view.scrollWheel)
        try await wait { places() == [-76, 772] }
        view.scrollWheel(with: try event(-20, -9, .changed, flags: .maskCommand))
        view.scrollWheel(with: try event(0, 0, .ended, after: 0.3, flags: .maskCommand))
        try await wait { places() == [24, 872] }
        XCTAssertEqual(model.selectedID, "0")
        XCTAssertEqual(view.magnification, size, "it was a swipe to its end")

        // Pressed before the fingers move, it is a zoom to its end.
        view.scrollWheel(with: try event(0, 0, .mayBegin))
        view.scrollWheel(with: try event(0, 20, .began, flags: .maskCommand))
        view.scrollWheel(with: try event(0, 20, .changed, flags: .maskCommand))
        XCTAssertEqual(view.magnification, size * exp(0.4), accuracy: 0.01)
        for _ in 0 ..< 5 { view.scrollWheel(with: try event(-60, 0, .changed)) }
        view.scrollWheel(with: try event(0, 0, .ended))
        XCTAssertEqual(model.selectedID, "0")
        XCTAssertEqual(places(), [24, 872])
    }

    func testALargerPictureMovesFirst() async throws {
        try skipIfTheScreenIsOff()
        let data = try png(3200, 2000)
        let model = try await makeModel(3) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        let view = try zoom()
        for _ in 0 ..< 6 { view.zoom(1) }
        let clip = view.contentView
        let size = try XCTUnwrap(view.documentView).frame.size
        let start = clip.bounds.origin
        XCTAssertGreaterThan(start.x, 10)
        try fingers(-10).forEach(view.scrollWheel)
        try momentum(-10).forEach(view.scrollWheel)
        try await wait { clip.bounds.minX > start.x + 5 }
        XCTAssertEqual(model.selectedID, "0")

        // The swipe that gets to the edge goes no further.
        clip.scroll(to: NSPoint(x: size.width - clip.bounds.width - 20, y: start.y))
        try fingers(-60).forEach(view.scrollWheel)
        XCTAssertEqual(model.selectedID, "0")
        clip.scroll(to: NSPoint(x: size.width - clip.bounds.width, y: start.y))
        XCTAssertFalse(view.canPan(-1))
        XCTAssertTrue(view.canPan(1))
        for _ in 0 ..< 3 { view.scrollWheel(with: try event(0, -1, isPrecise: false, after: 0.5)) }
        XCTAssertEqual(model.selectedID, "0", "a wheel goes down in it")
        try fingers(-60).forEach(view.scrollWheel)
        XCTAssertEqual(model.selectedID, "1", "a new one brings the next picture")
        try await wait { model.viewer !== view }
        try await wait { abs(view.magnification - view.startMagnification) < 0.001 }
    }

    func testALongPictureScrollsAsBefore() async throws {
        try skipIfTheScreenIsOff()
        let data = try png(700, 9000)
        let model = try await makeModel(3) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        let view = try zoom()
        XCTAssertFalse(view.showsWhole)
        for _ in 0 ..< 5 { view.scrollWheel(with: try event(0, -3, isPrecise: false, after: 0.5)) }
        try await wait { view.contentView.bounds.minY > 20 }
        XCTAssertEqual(model.selectedID, "0")
        let top = view.contentView.bounds.minY
        try (fingers(-4, -30) + momentum(-2, -20)).forEach(view.scrollWheel)
        try await wait { view.contentView.bounds.minY > top + 20 }
        XCTAssertEqual(model.selectedID, "0")
        view.scrollWheel(with: try event(0, -3, isPrecise: false, after: 0.5, flags: .maskCommand))
        XCTAssertLessThan(view.magnification, view.startMagnification, "still smaller with Command")
        try fingers(-30).forEach(view.scrollWheel)
        XCTAssertEqual(model.selectedID, "1", "from side to side there is nothing to see of it")
    }

    func testOnePictureStaysAsItIs() async throws {
        let data = try png(1600, 1000)
        let model = try await makeModel(1) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        let view = try zoom()
        XCTAssertEqual(zoomViews(in: try XCTUnwrap(window.contentView)).count, 1)
        try fingers(-60).forEach(view.scrollWheel)
        view.scrollWheel(with: try event(0, -1, isPrecise: false, after: 0.5))
        XCTAssertEqual(model.selectedID, "0")
        XCTAssertEqual(view.convert(view.bounds, to: nil).minX, 24, accuracy: 0.5)
    }

    func testOnlyOneIsLoadedInFullSize() async throws {
        let data = try png(16384, 2400)
        let model = try await makeModel(6) { _ in data }
        let loader = PictureLoader(model)
        func area(_ id: String) -> Int { (loader.pictures[id]?.cgImage(forProposedRect: nil, context: nil, hints: nil)).map { $0.width * $0.height } ?? 0 }
        func load() { loader.load([model.selected!] + model.nearImages.filter { $0 != model.selected }) }
        model.move(by: 2)
        load()
        try await wait { area("2") > 39_000_000 && area("1") > 0 && area("3") > 0 }
        XCTAssertEqual(loader.pictures.count, 3)
        XCTAssertLessThan(area("1") + area("3"), 17_000_000)
        XCTAssertEqual(loader.pictures["1"]?.size, loader.pictures["2"]?.size, "it stays as large when the rest of it comes")
        model.move(by: 1)
        load()
        XCTAssertLessThan(area("2"), 9_000_000, "gone before the next one comes")
        XCTAssertGreaterThan(area("3"), 0, "in view at once")
        XCTAssertNil(loader.pictures["1"])
        // More beside it is no reason to load it again.
        try await wait { area("3") > 39_000_000 }
        let large = loader.pictures["3"]
        load()
        XCTAssertTrue(loader.pictures["3"] === large)
        for _ in 0 ..< 2 {
            model.move(by: 1)
            load()
        }
        try await wait { area("5") > 39_000_000 && area("4") > 0 }
        XCTAssertEqual(Set(loader.pictures.keys), ["4", "5"])
        loader.stop()
        XCTAssertTrue(loader.pictures.isEmpty)
    }

    /// AppKit can keep the view for a while. It does not keep the picture.
    func testAViewThatIsDoneWithLetsItsPictureGo() throws {
        weak var picture: NSImage?
        let view = autoreleasepool {
            let image = NSImage(data: try! png(1600, 1000))!
            picture = image
            return ImageZoomView(image)
        }
        XCTAssertNotNil(picture)
        autoreleasepool { ZoomableImage.dismantleNSView(view, coordinator: ()) }
        XCTAssertNil(picture)
        XCTAssertNil(view.onScroll)
    }

    func testClosingLetsThePicturesGo() async throws {
        final class Weak { weak var it: AnyObject?; init(_ it: AnyObject?) { self.it = it } }
        let data = try png(1600, 1000)
        let model = try await makeModel(3) { _ in data }
        let window = makeWindow(width: 848), stage = NSView(frame: NSRect(x: 0, y: 0, width: 848, height: 600))
        window.contentView = stage
        defer { window.close() }
        autoreleasepool {
            let card = NSHostingView(rootView: ImageViewerOverlay(model: model, onCopy: {}, onSave: {}, onDismiss: {}))
            card.frame = stage.bounds
            stage.addSubview(card)
        }
        window.orderFrontRegardless()
        try await wait { zoomViews(in: stage).count == 2 && zoomViews(in: stage).allSatisfy { $0.documentView?.frame.width ?? 0 > 1 } }
        let pictures = autoreleasepool { zoomViews(in: stage).map { Weak(Mirror(reflecting: $0.documentView!).descendant("image") as? NSImage) } }
        XCTAssertEqual(pictures.filter { $0.it != nil }.count, 2)
        // As the stage takes a card away.
        autoreleasepool { stage.subviews.forEach { $0.removeFromSuperview() } }
        try await wait { pictures.allSatisfy { $0.it == nil } }
    }

    // MARK: The panel

    func testThePanelSwipesAndItsThumbnailsRoll() async throws {
        try skipIfTheScreenIsOff()
        let data = try png(1600, 1000)
        let model = try await makeModel(12) { _ in data }
        let swipe = PictureSwipe(model)
        swipe.reducesMotion = { false }
        let host = PaneImagesPanelHost(rootView: PaneImagesPanel(model: model, palette: ThemePresets.crispDark, swipe: swipe) {})
        host.safeAreaRegions = []
        let window = makeWindow(width: 800)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        host.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(host)
        NSLayoutConstraint.activate([host.topAnchor.constraint(equalTo: content.topAnchor), host.trailingAnchor.constraint(equalTo: content.trailingAnchor)])
        window.orderFrontRegardless()
        try await wait { swipe.area.height > 150 && swipe.step > 300 }
        XCTAssertTrue(host.isOnCard(NSPoint(x: swipe.area.midX, y: swipe.area.midY)))
        let size = host.frame.size

        let picture = NSPoint(x: swipe.area.midX, y: swipe.area.midY)
        try fingers(-10).dropLast().forEach { host.scroll(with: $0, at: picture) }
        XCTAssertEqual(swipe.offset, -100)
        host.scroll(with: try event(0, 0, .ended), at: picture)
        XCTAssertEqual(model.selectedID, "1")
        host.scroll(with: try event(0, -1, isPrecise: false, after: 0.5), at: picture)
        XCTAssertEqual(model.selectedID, "2")
        try await wait { !swipe.isSettling }
        XCTAssertEqual(host.frame.size, size)

        func scrollView(_ view: NSView) -> NSScrollView? { view.subviews.lazy.compactMap { $0 as? NSScrollView ?? scrollView($0) }.first }
        let row = try XCTUnwrap(scrollView(host))
        let frame = row.convert(row.bounds, to: host)
        XCTAssertFalse(frame.intersects(swipe.area))
        let start = row.contentView.bounds.minX
        for _ in 0 ..< 4 { host.scroll(with: try event(0, -3, isPrecise: false, after: 0.1), at: NSPoint(x: frame.midX, y: frame.midY)) }
        try await wait { row.contentView.bounds.minX > start + 20 }
        XCTAssertEqual(model.selectedID, "2", "the row moves, not the picture")
        XCTAssertNil(host.hitTest(NSPoint(x: host.frame.minX + 4, y: host.frame.midY)), "beside the card it is the terminal's")
    }

    // MARK: The arrows

    /// The system says how far a drag went, `NSEvent.mouseEvent` cannot.
    private final class Drag: NSEvent {
        var point = NSPoint.zero, by = NSPoint.zero
        override var type: NSEvent.EventType { .leftMouseDragged }
        override var locationInWindow: NSPoint { point }
        override var deltaX: CGFloat { by.x }
        override var deltaY: CGFloat { by.y }
    }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, count: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: count, pressure: 1
        ))
    }

    /// By way of the window, as what SwiftUI draws gets no click otherwise.
    private func click(_ point: NSPoint, in window: NSWindow, count: Int = 1, to path: NSPoint..., meanwhile: () -> Void = {}) throws {
        let target = try XCTUnwrap(window.contentView?.hitTest(point))
        window.sendEvent(try mouse(.leftMouseDown, point, in: window, count: count))
        meanwhile()
        var end = point
        for next in path {
            let drag = Drag()
            (drag.point, drag.by) = (next, NSPoint(x: next.x - end.x, y: end.y - next.y))
            target.mouseDragged(with: drag)
            end = next
        }
        window.sendEvent(try mouse(.leftMouseUp, end, in: window, count: count))
    }

    private func arrows(in view: NSView) -> PictureArrowsView? {
        view.subviews.lazy.compactMap { $0 as? PictureArrowsView ?? self.arrows(in: $0) }.first
    }

    /// The names of the arrows that show.
    private func shown(in window: NSWindow) -> [String] {
        (window.contentView.flatMap(arrows)?.subviews ?? []).filter { !$0.isHidden && $0.alphaValue > 0.99 }.compactMap { $0.accessibilityLabel() }
    }

    private func hidden(in window: NSWindow) -> Bool {
        window.contentView.flatMap(arrows)?.subviews.allSatisfy { $0.alphaValue < 0.01 } ?? false
    }

    private var previous: String { L10n.s("上一张", "Previous") }
    private var next: String { L10n.s("下一张", "Next") }

    private func point(_ pointer: NSPoint, in window: NSWindow) throws {
        try XCTUnwrap(window.contentView.flatMap(arrows)).mouseMoved(with: mouse(.mouseMoved, pointer, in: window))
    }

    func testTheArrowsBringTheOneBeforeAndTheOneAfter() async throws {
        let data = try png(1600, 1000)
        let model = try await makeModel(4) { _ in data }
        var closed = 0
        let (window, zoom) = try await open(model) { closed += 1 }
        defer { window.close() }
        let room = try zoom().convert(try zoom().bounds, to: nil)
        let left = NSPoint(x: 34, y: room.midY), right = NSPoint(x: 814, y: room.midY)
        try await wait { shown(in: window) == [next] }
        // 44 points in each direction.
        for (count, by) in [NSPoint(x: -21, y: -21), NSPoint(x: 21, y: 21), .zero].enumerated() {
            try click(NSPoint(x: right.x + by.x, y: right.y + by.y), in: window)
            XCTAssertEqual(model.selectedID, "\(count + 1)")
        }
        try await wait { shown(in: window) == [previous] }
        // The last one is there, and the hand goes on.
        for count in 4 ... 6 { try click(right, in: window, count: count) }
        XCTAssertEqual(model.selectedID, "3")
        XCTAssertEqual(try zoom().magnification, try zoom().startMagnification, "that is no double click")
        try click(left, in: window)
        try click(left, in: window, count: 2)
        XCTAssertEqual(model.selectedID, "1", "as many as there were clicks")
        try await wait { shown(in: window) == [previous, next] }
        try click(left, in: window)
        try await wait { shown(in: window) == [next] }
        XCTAssertEqual(model.selectedID, "0")
        XCTAssertEqual(closed, 0)

        // Where no arrow is, all is as before.
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        try click(left, in: window)
        XCTAssertGreaterThan(try zoom().magnification, try zoom().startMagnification)
        try click(left, in: window)
        try click(NSPoint(x: room.midX, y: room.maxY - 5), in: window)
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(model.selectedID, "0")
    }

    func testAClickThatJustMissesAnArrowDoesNothing() async throws {
        // It leaves much of the black free, also below the arrows.
        let data = try png(300, 1000)
        let model = try await makeModel(3) { _ in data }
        var closed = 0
        let (window, zoom) = try await open(model) { closed += 1 }
        defer { window.close() }
        model.move(by: 1)
        try await wait { model.viewer.map { ($0 as? ImageZoomView)?.documentView?.frame.width ?? 0 > 1 } ?? false && shown(in: window).count == 2 }
        let y = try zoom().convert(try zoom().bounds, to: nil).midY
        for x: CGFloat in [34, 814] {
            for by in [NSPoint(x: 0, y: 28), NSPoint(x: 0, y: -28), NSPoint(x: 28, y: 0), NSPoint(x: -28, y: 0), NSPoint(x: 30, y: 30)] {
                try click(NSPoint(x: x + by.x, y: y + by.y), in: window)
            }
            try click(NSPoint(x: x, y: y), in: window, to: NSPoint(x: x, y: y + 60))
        }
        XCTAssertEqual(closed, 0)
        XCTAssertEqual(model.selectedID, "1", "nor does one that lets go somewhere else")
        XCTAssertEqual(try zoom().magnification, try zoom().startMagnification)
        // Nor do those that come after the last picture, with the arrow gone and only the black there.
        // The system counts from one again when the hand moves a little, and only then asks who is there.
        let right = NSPoint(x: 814, y: y)
        for count in [1, 2, 3, 1] { try click(right, in: window, count: count) }
        try await wait { shown(in: window) == [previous] }
        try click(right, in: window)
        XCTAssertEqual(model.selectedID, "2")
        XCTAssertEqual(closed, 0)
        try click(NSPoint(x: 90, y: y), in: window)
        XCTAssertEqual(closed, 1, "further away it closes")
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        try click(right, in: window)
        XCTAssertEqual(closed, 2, "and later there too")
    }

    func testTheArrowsLeaveTheRestToAnEnlargedPicture() async throws {
        try skipIfTheScreenIsOff()
        let data = try png(3200, 2000)
        let model = try await makeModel(4) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        try await wait { shown(in: window) == [next] }
        let view = try zoom()
        let right = NSPoint(x: 814, y: view.convert(view.bounds, to: nil).midY)
        for _ in 0 ..< 6 { view.zoom(1) }
        let size = view.magnification, start = view.contentView.bounds.origin
        XCTAssertFalse(view.showsWhole)

        // A drag from the picture over the arrow, and those that begin on it.
        let beside = NSPoint(x: 700, y: right.y)
        try click(beside, in: window, to: right)
        XCTAssertLessThan(view.contentView.bounds.minX, start.x - 5)
        try click(right, in: window, to: beside)
        XCTAssertEqual(view.contentView.bounds.minX, start.x, accuracy: 1, "as far back")
        try click(right, in: window, to: beside, NSPoint(x: right.x - 5, y: right.y))
        XCTAssertGreaterThan(view.contentView.bounds.minX, start.x + 1, "it ends on the arrow, but is no click")
        XCTAssertEqual(model.selectedID, "0")
        XCTAssertEqual(view.magnification, size)

        func over() throws -> NSView { try XCTUnwrap(content.hitTest(right)) }
        XCTAssertTrue(try over() is PictureArrowsView)
        try fingers(-10).forEach(try over().scrollWheel)
        try await wait { view.contentView.bounds.minX > start.x + 5 }
        XCTAssertEqual(model.selectedID, "0", "the fingers move the picture")
        try over().scrollWheel(with: try event(0, 3, isPrecise: false, after: 0.5, flags: .maskCommand))
        XCTAssertGreaterThan(view.magnification, size, "and Command makes it larger")
        try over().smartMagnify(with: mouse(.leftMouseDown, right, in: window))
        XCTAssertEqual(view.magnification, view.startMagnification, "two fingers that tap twice make it whole")
        try over().smartMagnify(with: mouse(.leftMouseDown, right, in: window))
        XCTAssertFalse(view.showsWhole)

        try click(right, in: window)
        XCTAssertEqual(model.selectedID, "1", "the arrow itself still works")
        try await wait { model.viewer !== view }
        try (fingers(-60) + momentum(-60)).forEach(try over().scrollWheel)
        XCTAssertEqual(model.selectedID, "2", "and a swipe over it brings one picture")
    }

    /// The button is down on an arrow, and a key brings another picture.
    func testAKeyInTheMiddleOfAClick() async throws {
        try skipIfTheScreenIsOff()
        let wide = try png(1600, 1000), long = try png(700, 9000)
        let model = try await makeModel(3) { $0 == "0" ? wide : long }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        try await wait { shown(in: window) == [next] }
        let right = NSPoint(x: 814, y: try zoom().convert(try zoom().bounds, to: nil).midY)
        let first = try zoom()
        let content = try XCTUnwrap(window.contentView.flatMap(arrows))
        content.mouseDown(with: try mouse(.leftMouseDown, right, in: window))
        model.move(by: 1)
        try await wait { model.viewer !== first && !((model.viewer as? ImageZoomView)?.showsWhole ?? true) }
        let top = try zoom().contentView.bounds.minY
        let drag = Drag()
        (drag.point, drag.by) = (NSPoint(x: right.x, y: right.y + 80), NSPoint(x: 0, y: -80))
        content.mouseDragged(with: drag)
        XCTAssertEqual(try zoom().contentView.bounds.minY, top, "the hand holds the one before")
        content.mouseUp(with: try mouse(.leftMouseUp, drag.point, in: window))
        XCTAssertEqual(model.selectedID, "1")

        // It is the last one when the button goes up. A click after that is no follow-up.
        try click(right, in: window, meanwhile: { model.move(by: 1) })
        XCTAssertEqual(model.selectedID, "2")
        XCTAssertFalse(window.contentView?.hitTest(right) is PictureArrowsView)
    }

    func testOnePictureHasNoArrows() async throws {
        let data = try png(1600, 1000)
        let model = try await makeModel(1) { _ in data }
        let (window, zoom) = try await open(model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown(in: window), [])
        let y = try zoom().convert(try zoom().bounds, to: nil).midY
        for x: CGFloat in [34, 814] { XCTAssertFalse(window.contentView?.hitTest(NSPoint(x: x, y: y)) is PictureArrowsView) }
    }

    func testTheArrowsCanBePressedWithoutAMouse() async throws {
        let data = try png(1600, 1000)
        let model = try await makeModel(3) { _ in data }
        let (window, _) = try await open(model)
        defer { window.close() }
        try await wait { shown(in: window) == [next] }
        let both = try XCTUnwrap(window.contentView.flatMap(arrows)).subviews
        XCTAssertEqual(both.map { $0.accessibilityRole() }, [.button, .button])
        XCTAssertFalse(both[0].accessibilityPerformPress())
        XCTAssertTrue(both[1].accessibilityPerformPress())
        XCTAssertEqual(model.selectedID, "1")
    }

    private func openPanel(
        _ model: PaneImagesModel, palette: NekoxThemePalette = ThemePresets.crispDark, onEnlarge: @escaping () -> Void = {}
    ) async throws -> (window: NSWindow, host: PaneImagesPanelHost) {
        let host = PaneImagesPanelHost(rootView: PaneImagesPanel(model: model, palette: palette, swipe: PictureSwipe(model), onEnlarge: onEnlarge))
        host.safeAreaRegions = []
        let window = makeWindow(width: 800)
        let content = try XCTUnwrap(window.contentView)
        host.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(host)
        NSLayoutConstraint.activate([host.topAnchor.constraint(equalTo: content.topAnchor), host.trailingAnchor.constraint(equalTo: content.trailingAnchor)])
        window.orderFrontRegardless()
        try await wait { host.rootView.swipe.area.height >= 90 && host.rootView.swipe.step > 300 }
        return (window, host)
    }

    func testTheArrowsOfThePanelOnlyChangeThePicture() async throws {
        // The first one is high, the others are flat, and so is their room.
        let high = try png(1600, 1000), flat = try png(1600, 200)
        let model = try await makeModel(4) { $0 == "0" ? high : flat }
        var enlarged = 0
        let (window, host) = try await openPanel(model) { enlarged += 1 }
        defer { window.close() }
        let swipe = host.rootView.swipe
        try await wait { swipe.area.height > 200 }
        let area = host.convert(swipe.area, to: nil), height = swipe.area.height
        let right = NSPoint(x: area.maxX - 28, y: area.midY), left = NSPoint(x: area.minX + 28, y: area.midY)
        func isOnArrows(_ point: NSPoint) -> Bool { window.contentView?.hitTest(point) is PictureArrowsView }

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(hidden(in: window), "nobody is there")
        XCTAssertFalse(isOnArrows(right), "a click there makes the picture large")
        try point(NSPoint(x: area.midX, y: area.midY), in: window)
        try await wait { shown(in: window) == [next] }
        XCTAssertFalse(isOnArrows(NSPoint(x: area.midX, y: area.midY)))
        XCTAssertFalse(isOnArrows(left))
        for by in [CGPoint(x: 0, y: 25), CGPoint(x: 25, y: 0)] {
            let beside = NSPoint(x: right.x + by.x, y: right.y + by.y)
            XCTAssertTrue(isOnArrows(beside))
            try click(beside, in: window)
        }
        XCTAssertEqual(model.selectedID, "0")

        for count in 1 ... 3 {
            try point(right, in: window)
            try click(right, in: window)
            XCTAssertEqual(model.selectedID, "\(count)")
            // Long enough for the flat ones to take their place.
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(swipe.area.height, height, accuracy: 1, "the arrow stays under the pointer")
        }
        for _ in 0 ..< 3 { try click(right, in: window) }
        XCTAssertEqual(model.selectedID, "3")
        try click(left, in: window)
        XCTAssertEqual(model.selectedID, "2")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(enlarged, 0)
        try click(NSPoint(x: area.midX, y: area.midY), in: window)
        try await wait { enlarged == 1 }

        try XCTUnwrap(window.contentView.flatMap(arrows)).mouseExited(with: mouse(.mouseMoved, .zero, in: window))
        try await wait { hidden(in: window) && swipe.area.height < 100 }
        XCTAssertFalse(isOnArrows(host.convert(NSPoint(x: swipe.area.maxX - 28, y: swipe.area.midY), to: nil)))
    }

    func testTheArrowsOfThePanelForgetWhoIsGone() async throws {
        let high = try png(1600, 1000), flat = try png(1600, 200)
        let model = try await makeModel(3) { $0 == "0" ? high : flat }
        let (window, host) = try await openPanel(model)
        defer { window.close() }
        let swipe = host.rootView.swipe
        try await wait { swipe.area.height > 200 }
        let area = host.convert(swipe.area, to: nil)
        let right = NSPoint(x: area.maxX - 28, y: area.midY), left = NSPoint(x: area.minX + 28, y: area.midY)

        // Another app comes to the front, and the pointer leaves unseen.
        try point(right, in: window)
        try click(right, in: window)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(swipe.area.height, 200)
        let first = try XCTUnwrap(window.contentView.flatMap(arrows))
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        try await wait { hidden(in: window) && swipe.area.height < 100 }

        // The user goes to another terminal with a key.
        model.move(by: -1)
        try await wait { swipe.area.height > 200 }
        try point(right, in: window)
        try click(right, in: window)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(swipe.area.height, 200)
        model.focus(paneKey: "h1:b")
        try await wait { model.images.count == 3 && window.contentView.flatMap(arrows).map { $0 !== first } ?? false }
        model.move(by: 1)
        try await wait { hidden(in: window) && swipe.area.height < 100 }

        // Where no arrow is, the pointer is on none.
        model.move(by: -1)
        try await wait { swipe.area.height > 200 }
        let view = try XCTUnwrap(window.contentView.flatMap(arrows))
        var hovers: [Bool] = []
        view.content.onHover = { hovers.append($0) }
        try point(left, in: window)
        XCTAssertEqual(hovers, [])
        try point(right, in: window)
        XCTAssertEqual(hovers, [true])
        model.move(by: 1)
        try await wait { shown(in: window) == [previous, next] && swipe.area.height < 100 }
        view.content.onHover = { hovers.append($0) }
        try click(NSPoint(x: right.x, y: host.convert(swipe.area, to: nil).midY), in: window)
        XCTAssertEqual(model.selectedID, "2")
        XCTAssertEqual(hovers, [true, false], "the arrow is gone from under it")
    }

    /// From a flat one to a high one, whose middle is further down.
    func testTheArrowOfThePanelDoesNotRunAway() async throws {
        let high = try png(1600, 1000), flat = try png(1600, 200)
        let model = try await makeModel(4) { $0 == "0" ? flat : high }
        let (window, host) = try await openPanel(model)
        defer { window.close() }
        let swipe = host.rootView.swipe
        try await Task.sleep(for: .milliseconds(200))
        let area = host.convert(swipe.area, to: nil)
        XCTAssertLessThan(area.height, 100)
        let right = NSPoint(x: area.maxX - 28, y: area.midY)
        try point(right, in: window)
        for count in 1 ... 3 {
            try click(right, in: window)
            XCTAssertEqual(model.selectedID, "\(count)")
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertGreaterThan(swipe.area.height, 200)
    }

    /// Only for the eye: TEST_RUNNER_NEKOX_SHOTS names the folder.
    func testArrowShots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["NEKOX_SHOTS"] else { throw XCTSkip("no folder for the pictures") }
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        L10n.shared.language = .zhHans
        let dark = try madeUp(isDark: true), light = try madeUp(isDark: false)
        func shoot(_ window: NSWindow, _ name: String) async throws {
            try await Task.sleep(for: .milliseconds(500))
            let view = try XCTUnwrap(window.contentView)
            view.layoutSubtreeIfNeeded()
            let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: picture)
            try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: "\(folder)/\(name).png"))
        }
        for (pictures, kind) in [([dark, light, dark], "light"), ([light, dark, light], "dark")] {
            let model = try await makeModel(3, from: .now) { pictures[Int($0) ?? 0] }
            let (window, zoom) = try await open(model)
            window.contentView?.wantsLayer = true
            window.backgroundColor = .darkGray
            try await shoot(window, "large-first-\(kind == "light" ? "dark" : "light")")
            model.move(by: 1)
            try await shoot(window, "large-\(kind)")
            let y = try zoom().convert(try zoom().bounds, to: nil).midY
            try? point(NSPoint(x: 814, y: y), in: window)
            try await shoot(window, "large-hover-\(kind)")
            window.close()
        }
        for (palette, name) in [(ThemePresets.crispDark, "dark"), (ThemePresets.crispLight, "light"), (ThemePresets.gruvboxDark, "gruvbox")] {
            for (picture, kind) in [(dark, "dark"), (light, "light")] {
                let model = try await makeModel(3, from: .now) { _ in picture }
                model.move(by: 1)
                let (window, host) = try await openPanel(model, palette: palette)
                window.backgroundColor = palette.bgTerminal.nsColor
                window.setContentSize(NSSize(width: 420, height: 380))
                try await Task.sleep(for: .milliseconds(300))
                let area = host.convert(host.rootView.swipe.area, to: nil)
                try await shoot(window, "card-\(name)-on-\(kind)-away")
                try? point(NSPoint(x: area.midX, y: area.midY), in: window)
                try await shoot(window, "card-\(name)-on-\(kind)")
                try? point(NSPoint(x: area.maxX - 28, y: area.midY), in: window)
                try await shoot(window, "card-\(name)-on-\(kind)-hover")
                window.close()
            }
        }
    }

    /// A page with some lines on it, like the ones that agents send.
    private func madeUp(isDark: Bool) throws -> Data {
        let size = NSSize(width: 1600, height: 1000)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (isDark ? NSColor(white: 0.11, alpha: 1) : .white).setFill()
        NSRect(origin: .zero, size: size).fill()
        for row in 0 ..< 14 {
            (row == 0 ? NSColor.systemBlue : NSColor(white: isDark ? 0.45 : 0.75, alpha: 1)).setFill()
            NSRect(x: 60, y: 900 - CGFloat(row) * 62, width: 900 + CGFloat(row * 197 % 560), height: 26).fill()
        }
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
