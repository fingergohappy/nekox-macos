import AppKit
@testable import Nekox
import SwiftUI
import XCTest

/// The icons for the states of agents. A single one that moves keeps macOS busy with the whole screen for as long as it is shown.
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

    func testNothingMovesInASidebarWithBusyAgents() throws {
        let states: [AgentState] = [.running, .running, .waiting, .done, .idle]
        let host = HostConfig(id: "local", label: "mini", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore(fileURL: nil))
        state.snapshots = [HostSnapshot(host: host, online: true, error: "", items: states.enumerated().map { at, state in
            AgentItem(
                key: "local:%\(at)", pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%\(at)", session: "main", windowIndex: at, windowName: "win", fgCommand: "claude", cwd: "/tmp"),
                provider: .claude, state: state, displayName: "agent \(at)"
            )
        })]
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        let view = try show(SidebarView(
            appState: state, navModel: nav, chromeState: SidebarChromeState(palette: ThemePresets.crispDark, focusZone: .terminal, sidebarWidth: 300),
            onSelectRow: { _ in }, onCommitItem: { _, _ in }, onToggleHost: { _ in }, onToggleSession: { _ in }, onFocusSidebar: {}, onFilterChange: { _ in },
            onToggleBareShells: {}, onCycleHostFilter: {}
        ), NSSize(width: 300, height: 480))
        XCTAssertEqual(moving(view.layer), [])
    }

    func testNothingMovesInAnyState() throws {
        for state in AgentState.allCases {
            let view = try show(AgentStatusGlyph(state: state, palette: ThemePresets.crispLight, size: 12), NSSize(width: 40, height: 40))
            XCTAssertEqual(moving(view.layer), [], state.rawValue)
        }
    }

    /// Also for somebody who cannot tell the colors: what is compared is only how much of each point is covered.
    func testTheStatesDifferInShape() throws {
        func cover(_ state: AgentState, _ palette: NekoxThemePalette, _ size: CGFloat) throws -> [Double] {
            let renderer = ImageRenderer(content: AgentStatusGlyph(state: state, palette: palette, size: size))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage), side = Int(size * 2)
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return stride(from: 3, to: bytes.count, by: 4).map { Double(bytes[$0]) / 255 }
        }
        for palette in [ThemePresets.crispDark, ThemePresets.crispLight] {
            for size in [11, 12, 13] as [CGFloat] {
                let covers = try AgentState.allCases.map { ($0, try cover($0, palette, size)) }
                for (at, one) in covers.enumerated() {
                    for other in covers.dropFirst(at + 1) {
                        // In points of the screen, of the 121 to 169 that an icon has.
                        let difference = zip(one.1, other.1).map { abs($0 - $1) }.reduce(0, +) / 4
                        XCTAssertGreaterThan(difference, 12, "\(one.0) and \(other.0), \(size) points, dark: \(palette.isDark)")
                    }
                }
            }
        }
    }
}
