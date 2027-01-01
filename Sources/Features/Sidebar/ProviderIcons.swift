import AppKit
import Foundation
import SwiftUI

@MainActor
public enum ProviderIconAssets {
    private static var cache: [SidebarIconKind: NSImage] = [:]
    private static var missed = Set<SidebarIconKind>()
    private static var grays: [SidebarIconKind: NSImage] = [:]

    /// The same without its colors.
    static func gray(_ kind: SidebarIconKind) -> NSImage? {
        if let cached = grays[kind] { return cached }
        guard let image = image(for: kind) else { return nil }
        let gray = NSImage(size: image.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            image.draw(in: rect)
            context.setBlendMode(.saturation)
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(rect)
            image.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        grays[kind] = gray
        return gray
    }

    public static func image(for kind: SidebarIconKind) -> NSImage? {
        guard let resourceName = kind.bundledAssetName else { return nil }
        if let cached = cache[kind] { return cached }
        if missed.contains(kind) { return nil }

        let url =
            Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "Providers")
            ?? Bundle.main.url(forResource: resourceName, withExtension: "png")
        guard let url, let img = NSImage(contentsOf: url) else {
            missed.insert(kind)
            return nil
        }
        img.isTemplate = false
        cache[kind] = img
        return img
    }
}

public enum SidebarIconKind: String, Codable, Sendable, Equatable, CaseIterable {
    case claude
    case codex
    case agy
    case pi
    case opencode
    case editor
    case shell

    public var bundledAssetName: String? {
        switch self {
        case .agy: "agy"
        case .claude: "claude"
        case .codex: "codex"
        case .pi: "pi"
        case .opencode, .editor, .shell: nil
        }
    }

    private static let editorCommands: Set<String> = [
        "nvim", "vim", "vi", "hx", "helix",
    ]

    public static func resolve(for item: AgentItem) -> SidebarIconKind {
        switch item.provider {
        case .claude:
            return .claude
        case .codex:
            return .codex
        case .agy:
            return .agy
        case .pi:
            return .pi
        case .opencode:
            return .opencode
        case .shell:
            let fgBase = (item.pane.fgCommand as NSString).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if editorCommands.contains(fgBase) {
                return .editor
            }
            let winLeading = item.pane.windowName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "·" || $0 == ":" || $0 == "-" })
                .first
                .map(String.init) ?? ""
            if editorCommands.contains(winLeading) {
                return .editor
            }
            return .shell
        }
    }

    public func foregroundColor(in palette: NekoxThemePalette) -> Color {
        switch self {
        case .claude:
            palette.stateWaiting.swiftUIColor
        case .codex:
            palette.borderFocusSidebar.swiftUIColor
        case .agy:
            palette.ansi(4)
        case .pi:
            palette.ansi(5)
        case .opencode:
            palette.stateRunning.swiftUIColor
        case .editor, .shell:
            palette.brandShell.swiftUIColor
        }
    }

    public func badgeBackgroundColor(in palette: NekoxThemePalette) -> Color {
        switch self {
        case .claude, .codex, .agy, .pi, .opencode:
            foregroundColor(in: palette).opacity(palette.isDark ? 0.15 : 0.11)
        case .editor, .shell:
            palette.brandShell.swiftUIColor.opacity(0.12)
        }
    }
}

public struct ProviderIconView: View {
    public let kind: SidebarIconKind
    public let palette: NekoxThemePalette
    public var compact: Bool = false
    /// What the agent does. Nil where that is not shown, and for a terminal.
    public var status: AgentStatus?

    public init(kind: SidebarIconKind, palette: NekoxThemePalette, compact: Bool = false, status: AgentStatus? = nil) {
        self.status = status
        self.kind = kind
        self.palette = palette
        self.compact = compact
    }

    public var body: some View {
        let isIdle = status?.isGray == true
        let fg = isIdle ? palette.textSecondary.swiftUIColor : kind.foregroundColor(in: palette)
        let brandImage = isIdle ? ProviderIconAssets.gray(kind) : ProviderIconAssets.image(for: kind)
        icon(brandImage: brandImage, color: fg, opacity: isIdle ? palette.isDark ? 0.8 : 0.55 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(kind.label(status))
            .accessibilityHidden(status == nil)
    }

    @ViewBuilder
    private func icon(brandImage: NSImage?, color fg: Color, opacity: Double) -> some View {
        if compact {
            bareIcon(brandImage: brandImage, fallbackColor: fg, boxSize: 13, symbolSize: 11, glyphSize: 11).opacity(opacity)
        } else {
            bareIcon(brandImage: brandImage, fallbackColor: fg, boxSize: 13, symbolSize: 11.5, glyphSize: 12)
                .opacity(opacity)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(palette.isDark ? palette.veil(0.07) : palette.bgTerminal.swiftUIColor.opacity(0.92))
                        .shadow(
                            color: palette.isDark ? Color.clear : Color.black.opacity(0.05),
                            radius: 1,
                            x: 0,
                            y: 0.5
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(palette.veil(dark: 0.10, light: 0.07), lineWidth: 0.5)
                )
        }
    }

    @ViewBuilder
    private func bareIcon(
        brandImage: NSImage?,
        fallbackColor: Color,
        boxSize: CGFloat,
        symbolSize: CGFloat,
        glyphSize: CGFloat
    ) -> some View {
        if let brandImage {
            Image(nsImage: brandImage)
                .interpolation(.high)
                .resizable()
                .scaledToFit()
                .frame(width: boxSize, height: boxSize)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else if kind == .shell || kind == .editor {
            Image(systemName: kind == .shell ? "terminal" : "doc.text")
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(0.88))
                .frame(width: boxSize, height: boxSize)
        } else {
            glyph(color: fallbackColor)
                .frame(width: glyphSize, height: glyphSize)
                .frame(width: boxSize, height: boxSize)
        }
    }

    @ViewBuilder
    private func glyph(color: Color) -> some View {
        switch kind {
        case .claude:
            ClaudeGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
        case .codex:
            CodexGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
        case .agy:
            AgyGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        case .pi:
            PiGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
        case .opencode:
            OpenCodeGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        case .editor:
            EditorGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        case .shell:
            ShellGlyphShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct ClaudeGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: w * 0.50, y: h * 0.09))
        path.addLine(to: CGPoint(x: w * 0.50, y: h * 0.91))
        path.move(to: CGPoint(x: w * 0.15, y: h * 0.29))
        path.addLine(to: CGPoint(x: w * 0.85, y: h * 0.71))
        path.move(to: CGPoint(x: w * 0.85, y: h * 0.29))
        path.addLine(to: CGPoint(x: w * 0.15, y: h * 0.71))
        return path
    }
}

private struct CodexGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: w * 0.34, y: h * 0.25))
        path.addLine(to: CGPoint(x: w * 0.12, y: h * 0.50))
        path.addLine(to: CGPoint(x: w * 0.34, y: h * 0.75))
        path.move(to: CGPoint(x: w * 0.66, y: h * 0.25))
        path.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
        path.addLine(to: CGPoint(x: w * 0.66, y: h * 0.75))
        path.move(to: CGPoint(x: w * 0.56, y: h * 0.16))
        path.addLine(to: CGPoint(x: w * 0.44, y: h * 0.84))
        return path
    }
}

private struct AgyGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: w * 0.14, y: h * 0.86))
        path.addQuadCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.12),
            control: CGPoint(x: w * 0.30, y: h * 0.14)
        )
        path.addQuadCurve(
            to: CGPoint(x: w * 0.86, y: h * 0.86),
            control: CGPoint(x: w * 0.70, y: h * 0.14)
        )
        path.move(to: CGPoint(x: w * 0.28, y: h * 0.74))
        path.addQuadCurve(
            to: CGPoint(x: w * 0.72, y: h * 0.74),
            control: CGPoint(x: w * 0.50, y: h * 0.44)
        )
        return path
    }
}

private struct PiGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: w * 0.14, y: h * 0.28))
        path.addLine(to: CGPoint(x: w * 0.86, y: h * 0.28))
        path.move(to: CGPoint(x: w * 0.35, y: h * 0.28))
        path.addLine(to: CGPoint(x: w * 0.32, y: h * 0.82))
        path.move(to: CGPoint(x: w * 0.67, y: h * 0.28))
        path.addLine(to: CGPoint(x: w * 0.67, y: h * 0.72))
        path.addQuadCurve(
            to: CGPoint(x: w * 0.82, y: h * 0.80),
            control: CGPoint(x: w * 0.68, y: h * 0.84)
        )
        return path
    }
}

private struct OpenCodeGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        let outer = CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.72, height: h * 0.72)
        path.addRoundedRect(in: outer, cornerSize: CGSize(width: w * 0.16, height: h * 0.16))
        path.move(to: CGPoint(x: w * 0.36, y: h * 0.38))
        path.addLine(to: CGPoint(x: w * 0.64, y: h * 0.38))
        path.addLine(to: CGPoint(x: w * 0.64, y: h * 0.62))
        path.addLine(to: CGPoint(x: w * 0.36, y: h * 0.62))
        path.closeSubpath()
        return path
    }
}

private struct EditorGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.addRect(CGRect(x: w * 0.22, y: h * 0.18, width: w * 0.56, height: h * 0.64))
        path.move(to: CGPoint(x: w * 0.36, y: h * 0.38))
        path.addLine(to: CGPoint(x: w * 0.64, y: h * 0.38))
        path.move(to: CGPoint(x: w * 0.36, y: h * 0.58))
        path.addLine(to: CGPoint(x: w * 0.54, y: h * 0.58))
        return path
    }
}

private struct ShellGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: w * 0.20, y: h * 0.28))
        path.addLine(to: CGPoint(x: w * 0.44, y: h * 0.50))
        path.addLine(to: CGPoint(x: w * 0.20, y: h * 0.72))
        path.move(to: CGPoint(x: w * 0.54, y: h * 0.72))
        path.addLine(to: CGPoint(x: w * 0.80, y: h * 0.72))
        return path
    }
}

extension NekoxThemePalette {
    /// A terminal colour, strong enough for an icon in the sidebar.
    func ansi(_ index: Int) -> Color {
        guard ansiPalette.indices.contains(index) else { return borderFocusSidebar.swiftUIColor }
        return ansiPalette[index].ensuringContrast(against: bgSidebar, minRatio: 3, preferLight: isDark).swiftUIColor
    }
}
