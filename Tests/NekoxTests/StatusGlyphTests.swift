import AppKit
@testable import Nekox
import SwiftUI
import XCTest

/// What shows the state of an agent. A single thing that moves keeps macOS busy with the whole screen for as long as it is shown.
@MainActor
final class StatusGlyphTests: XCTestCase {
    private func show(_ view: some View, _ size: NSSize) throws -> NSView {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        window.orderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        if !WindowSight(window).isSeen { throw XCTSkip("What is covered may have stopped only for that") }
        return host
    }

    private func moving(_ layer: CALayer?) -> [String] {
        guard let layer else { return [] }
        return (layer.animationKeys() ?? []).map { "\(type(of: layer)) \($0)" } + (layer.sublayers ?? []).flatMap(moving) + moving(layer.mask)
    }

    private func item(_ state: AgentState, at: Int = 0, provider: AgentProvider = .claude, unread: Bool = false, failed: Bool = false) -> AgentItem {
        var item = AgentItem(
            key: "local:%\(at)", pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%\(at)", session: "main", windowIndex: at, windowName: "win", fgCommand: "claude", cwd: "/tmp"),
            provider: provider, state: state, unreadDone: unread, displayName: "agent \(at)"
        )
        item.hasFailed = failed
        return item
    }

    /// An icon and a cat as they are in a row.
    private func sign(_ status: AgentStatus, _ palette: NekoxThemePalette) -> some View {
        HStack(spacing: 4) {
            ProviderIconView(kind: .claude, palette: palette, compact: true, status: status).frame(width: 22, height: 22).ring(of: status, palette, cornerRadius: 6).padding(3)
            Color.clear.frame(width: 14, height: 14).overlay { AgentStatusCat(status: status, palette: palette) }
        }
    }

    /// How much of each point is covered, at two points for each of the view.
    private func cover(_ view: some View) throws -> (width: Int, values: [Double]) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, stride(from: 3, to: bytes.count, by: 4).map { Double(bytes[$0]) / 255 })
    }

    // MARK: - Nothing moves

    func testNothingMovesInASidebarWithBusyAgents() throws {
        let host = HostConfig(id: "local", label: "mini", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore(fileURL: nil))
        let states: [AgentState] = [.running, .running, .waiting, .done, .idle]
        func sync(_ nav: SidebarNavigationModel, _ states: [AgentState]) {
            state.snapshots = [HostSnapshot(host: host, online: true, error: "", items: states.enumerated().map { item($1, at: $0) } + [item(.idle, at: 8, failed: true), item(.idle, at: 9, provider: .shell)])]
            nav.sync(with: state.projection)
        }
        let nav = SidebarNavigationModel()
        sync(nav, states)
        let view = try show(SidebarView(
            appState: state, navModel: nav, chromeState: SidebarChromeState(palette: ThemePresets.crispDark, focusZone: .terminal, sidebarWidth: 300),
            onSelectRow: { _ in }, onCommitItem: { _, _ in }, onToggleHost: { _ in }, onToggleSession: { _ in }, onFocusSidebar: {}, onFilterChange: { _ in },
            onToggleBareShells: {}, onCycleHostFilter: {}
        ), NSSize(width: 300, height: 480))
        XCTAssertEqual(moving(view.layer), [])
        // Nor is anything left when the states have changed.
        sync(nav, states.reversed())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        XCTAssertEqual(moving(view.layer), [])
    }

    func testNothingMovesInAnyState() throws {
        for status in AgentStatus.allCases {
            let view = try show(sign(status, ThemePresets.crispLight), NSSize(width: 60, height: 40))
            XCTAssertEqual(moving(view.layer), [], "\(status)")
        }
    }

    // MARK: - What is shown

    func testWhichStateIsShown() {
        XCTAssertEqual(AgentState.allCases.map { AgentStatus(item($0)) }, [.waiting, .running, .done, .idle])
        XCTAssertEqual(AgentStatus(item(.idle, unread: true)), .done)
        XCTAssertEqual(AgentStatus(item(.running, unread: true)), .running)
        XCTAssertEqual(AgentStatus(item(.idle, unread: true, failed: true)), .failed)
        XCTAssertNil(AgentStatus(item(.idle, provider: .shell)), "a terminal looks as always")
        XCTAssertEqual(AgentStatus.allCases.filter(\.hasCat), [.waiting, .done, .failed])
        func asleep(_ state: AgentState, unread: Bool = false, _ sleep: AxonPaneSleep.State = .asleep) -> AgentStatus? {
            var item = item(state, unread: unread)
            item.sleep = AxonPaneSleep(state: sleep, cols: 80, rows: 24)
            return AgentStatus(item)
        }
        XCTAssertEqual([asleep(.idle), asleep(.idle, .ending), asleep(.idle, unread: true), asleep(.waiting), asleep(.idle, .failed), asleep(.idle, .waking)],
                       [.asleep, .asleep, .asleepUnread, .asleepWaiting, .cannotWake, .waking])
        for status in AgentStatus.allCases where status.hasMoon { XCTAssertTrue(status.isGray && !status.hasCat && !status.hasRing, "\(status)") }
    }

    func testWhatIsReadOut() {
        for status in AgentStatus.allCases {
            let label = SidebarIconKind.codex.label(status)
            XCTAssertTrue(label.contains("Codex") && label.contains(status.title), label)
        }
        XCTAssertEqual(Set(AgentStatus.allCases.map(\.title)).count, AgentStatus.allCases.count)
        XCTAssertEqual(SidebarIconKind.shell.label(nil), "")
    }

    /// Also for somebody who cannot tell the colors: what is compared is only how much of each point is covered.
    func testTheStatesDifferInShape() throws {
        for palette in [ThemePresets.crispDark, ThemePresets.crispLight] {
            let covers = try AgentStatus.allCases.map { ($0, try cover(sign($0, palette)).values) }
            for (at, one) in covers.enumerated() {
                // On purpose alike: who works and who wakes up, and the two sleepers that need the user.
                for other in covers.dropFirst(at + 1) where !(one.0.hasRing && other.0.hasRing) && !(one.0.hasWarning && other.0.hasWarning) {
                    // In points of the screen. A cat has about 100.
                    let difference = zip(one.1, other.1).map { abs($0 - $1) }.reduce(0, +) / 4
                    XCTAssertGreaterThan(difference, 12, "\(one.0) and \(other.0), dark: \(palette.isDark)")
                }
            }
        }
    }

    /// At this size two eyes that meet look like one wave.
    func testTheGladCatHasTwoEyes() throws {
        let (width, values) = try cover(AgentStatusCat(status: .done, palette: ThemePresets.crispDark))
        XCTAssertEqual(width, 28)
        for row in 12 ..< 21 {
            XCTAssertGreaterThan(values[row * width + 13], 0.95, "row \(row)")
            XCTAssertGreaterThan(values[row * width + 14], 0.95, "row \(row)")
        }
        XCTAssertLessThan(try XCTUnwrap((12 ..< 21).map { values[$0 * width + 8] }.min()), 0.3)
    }

    func testAnIdleAgentKeepsItsIconWithoutItsColors() throws {
        let gray = try XCTUnwrap(ProviderIconAssets.gray(.claude)), image = try XCTUnwrap(ProviderIconAssets.image(for: .claude))
        XCTAssertEqual(gray.size, image.size)
        let picture = try XCTUnwrap(gray.tiffRepresentation.flatMap(NSBitmapImageRep.init)), before = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init))
        var seen = 0
        for x in stride(from: 0, to: picture.pixelsWide, by: max(1, picture.pixelsWide / 40)) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: max(1, picture.pixelsHigh / 40)) {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.5 else { continue }
                seen += 1
                XCTAssertLessThan(color.saturationComponent, 0.06)
            }
        }
        XCTAssertGreaterThan(seen, 50)
        XCTAssertEqual(picture.colorAt(x: 0, y: 0)?.alphaComponent ?? 0, before.colorAt(x: 0, y: 0)?.alphaComponent ?? 0, accuracy: 0.02)
    }
}
