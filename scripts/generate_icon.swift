#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a macOS squircle icon in exact-pixel bitmaps and packages Resources/AppIcon.icns.
// Theme: Crisp Dark graphite base (#1E222B -> #111214) + cobalt/cyan geometric "N" terminal emblem.

let fileManager = FileManager.default
let scriptURL = URL(fileURLWithPath: #filePath)
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let outputURL = repoRoot
    .appendingPathComponent("Resources", isDirectory: true)
    .appendingPathComponent("AppIcon.icns")

func rgba(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func makeSquirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    // Smooth continuous-curve squircle approximated cleanly via CGPath superellipse-style curves.
    let path = CGMutablePath()
    let x = rect.minX
    let y = rect.minY
    let w = rect.width
    let h = rect.height
    let r = min(radius, min(w, h) * 0.5)
    let k = r * 0.5522847498 * 1.12
    let c = min(r * 1.18, min(w, h) * 0.5)

    path.move(to: CGPoint(x: x + c, y: y))
    path.addLine(to: CGPoint(x: x + w - c, y: y))
    path.addCurve(
        to: CGPoint(x: x + w, y: y + c),
        control1: CGPoint(x: x + w - c + k, y: y),
        control2: CGPoint(x: x + w, y: y + c - k)
    )
    path.addLine(to: CGPoint(x: x + w, y: y + h - c))
    path.addCurve(
        to: CGPoint(x: x + w - c, y: y + h),
        control1: CGPoint(x: x + w, y: y + h - c + k),
        control2: CGPoint(x: x + w - c + k, y: y + h)
    )
    path.addLine(to: CGPoint(x: x + c, y: y + h))
    path.addCurve(
        to: CGPoint(x: x, y: y + h - c),
        control1: CGPoint(x: x + c - k, y: y + h),
        control2: CGPoint(x: x, y: y + h - c + k)
    )
    path.addLine(to: CGPoint(x: x, y: y + c))
    path.addCurve(
        to: CGPoint(x: x + c, y: y),
        control1: CGPoint(x: x, y: y + c - k),
        control2: CGPoint(x: x + c - k, y: y)
    )
    path.closeSubpath()
    return path
}

func renderIcon(pixelSize: Int) -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to create bitmap for \(pixelSize)px")
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create graphics context for \(pixelSize)px")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsContext
    defer { NSGraphicsContext.restoreGraphicsState() }

    let ctx = nsContext.cgContext
    let size = CGFloat(pixelSize)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

    let s = size / 1024.0
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // Outer macOS HIG icon canvas margin (~10% inset so dock shadow has room).
    let bodyRect = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let squircle = makeSquirclePath(in: bodyRect, radius: 184 * s)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -22 * s),
        blur: 38 * s,
        color: rgba(0x000000, alpha: 0.42)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(0x111214))
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped graphite-carbon surface
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    if let bgGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0x232833), rgba(0x161920), rgba(0x101215)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    ) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: size * 0.5, y: bodyRect.maxY),
            end: CGPoint(x: size * 0.5, y: bodyRect.minY),
            options: []
        )
    }

    // Subtle cobalt ambient glow (top-left) + cyan ambient glow (bottom-right)
    if let cobaltGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0x3B82F6, alpha: 0.24), rgba(0x3B82F6, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            cobaltGlow,
            startCenter: CGPoint(x: 270 * s, y: 760 * s),
            startRadius: 0,
            endCenter: CGPoint(x: 270 * s, y: 760 * s),
            endRadius: 430 * s,
            options: []
        )
    }

    if let cyanGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0x22D3EE, alpha: 0.20), rgba(0x22D3EE, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            cyanGlow,
            startCenter: CGPoint(x: 760 * s, y: 260 * s),
            startRadius: 0,
            endCenter: CGPoint(x: 760 * s, y: 260 * s),
            endRadius: 400 * s,
            options: []
        )
    }

    // Very subtle terminal grid scanlines for texture (skip on tiny sizes to keep crisp)
    if pixelSize >= 128 {
        ctx.setStrokeColor(rgba(0xFFFFFF, alpha: 0.025))
        ctx.setLineWidth(max(1.0, 2.0 * s))
        var y = bodyRect.minY + 46 * s
        while y < bodyRect.maxY {
            ctx.move(to: CGPoint(x: bodyRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: bodyRect.maxX, y: y))
            y += 46 * s
        }
        ctx.strokePath()
    }

    // Inner inset glass rim
    let innerRect = bodyRect.insetBy(dx: 28 * s, dy: 28 * s)
    let innerSquircle = makeSquirclePath(in: innerRect, radius: 158 * s)
    ctx.addPath(innerSquircle)
    ctx.setStrokeColor(rgba(0xFFFFFF, alpha: 0.07))
    ctx.setLineWidth(max(1.0, 2.5 * s))
    ctx.strokePath()

    // Geometric "N" terminal monogram
    let leftX = 310 * s
    let rightX = 714 * s
    let bottomY = 290 * s
    let topY = 734 * s
    let strokeW = 92 * s

    // Subtle monogram glow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -4 * s),
        blur: 32 * s,
        color: rgba(0x3B82F6, alpha: 0.35)
    )

    // Left vertical pillar (cool slate-white)
    let leftBar = CGPath(
        roundedRect: CGRect(x: leftX - strokeW * 0.5, y: bottomY, width: strokeW, height: topY - bottomY),
        cornerWidth: strokeW * 0.34,
        cornerHeight: strokeW * 0.34,
        transform: nil
    )
    ctx.addPath(leftBar)
    ctx.setFillColor(rgba(0xE6EAF0))
    ctx.fillPath()

    // Right vertical pillar (cool slate-white)
    let rightBar = CGPath(
        roundedRect: CGRect(x: rightX - strokeW * 0.5, y: bottomY, width: strokeW, height: topY - bottomY),
        cornerWidth: strokeW * 0.34,
        cornerHeight: strokeW * 0.34,
        transform: nil
    )
    ctx.addPath(rightBar)
    ctx.setFillColor(rgba(0xE6EAF0))
    ctx.fillPath()
    ctx.restoreGState()

    // Cobalt -> Cyan diagonal slash completing the "N"
    let slashPath = CGMutablePath()
    let half = strokeW * 0.52
    slashPath.move(to: CGPoint(x: leftX - half * 0.85, y: topY))
    slashPath.addLine(to: CGPoint(x: leftX + half * 1.15, y: topY))
    slashPath.addLine(to: CGPoint(x: rightX + half * 0.85, y: bottomY))
    slashPath.addLine(to: CGPoint(x: rightX - half * 1.15, y: bottomY))
    slashPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: 0),
        blur: 28 * s,
        color: rgba(0x22D3EE, alpha: 0.45)
    )
    ctx.addPath(slashPath)
    ctx.clip()
    if let accentGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0x3B82F6), rgba(0x06B6D4), rgba(0x22D3EE)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    ) {
        ctx.drawLinearGradient(
            accentGrad,
            start: CGPoint(x: leftX, y: topY),
            end: CGPoint(x: rightX, y: bottomY),
            options: []
        )
    }
    ctx.restoreGState()

    // Terminal cursor accent pill tucked below the "N" (prompt/live heartbeat cue)
    let cursorW = 148 * s
    let cursorH = 26 * s
    let cursorRect = CGRect(x: 512 * s - cursorW * 0.5, y: 208 * s, width: cursorW, height: cursorH)
    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: 18 * s,
        color: rgba(0x22D3EE, alpha: 0.55)
    )
    let cursorPath = CGPath(
        roundedRect: cursorRect,
        cornerWidth: cursorH * 0.5,
        cornerHeight: cursorH * 0.5,
        transform: nil
    )
    ctx.addPath(cursorPath)
    ctx.setFillColor(rgba(0x22D3EE))
    ctx.fillPath()
    ctx.restoreGState()

    // Top-edge specular highlight rim
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(0xFFFFFF, alpha: 0.16))
    ctx.setLineWidth(max(1.0, 4.0 * s))
    ctx.strokePath()

    ctx.restoreGState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG for \(pixelSize)px")
    }
    return pngData
}

let tempDir = fileManager.temporaryDirectory
    .appendingPathComponent("nekox-icon-\(UUID().uuidString).iconset", isDirectory: true)
try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: tempDir) }

let iconSpecs: [(name: String, size: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

var cache: [Int: Data] = [:]
for spec in iconSpecs {
    let data = cache[spec.size] ?? renderIcon(pixelSize: spec.size)
    cache[spec.size] = data
    try data.write(to: tempDir.appendingPathComponent(spec.name), options: .atomic)
}

try fileManager.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", tempDir.path, "-o", outputURL.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(process.terminationStatus)
}

let attrs = try fileManager.attributesOfItem(atPath: outputURL.path)
let bytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
print("Generated \(outputURL.path) (\(bytes) bytes)")
