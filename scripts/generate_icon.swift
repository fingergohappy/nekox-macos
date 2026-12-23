#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a macOS HIG squircle icon from Resources/AppIconMaster.png into exact-pixel
// bitmaps (16..1024) and packages Resources/AppIcon.icns.

let fileManager = FileManager.default
let scriptURL = URL(fileURLWithPath: #filePath)
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let resourcesDir = repoRoot.appendingPathComponent("Resources", isDirectory: true)
let masterURL = resourcesDir.appendingPathComponent("AppIconMaster.png")
let outputURL = resourcesDir.appendingPathComponent("AppIcon.icns")

guard let masterData = try? Data(contentsOf: masterURL),
      let masterRep = NSBitmapImageRep(data: masterData),
      let masterImage = masterRep.cgImage
else {
    fputs("Failed to load master icon artwork at \(masterURL.path)\n", stderr)
    exit(1)
}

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
    // Outer macOS HIG icon canvas margin (~10% inset so dock shadow has room).
    let bodyRect = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let squircle = makeSquirclePath(in: bodyRect, radius: 184 * s)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -20 * s),
        blur: 36 * s,
        color: rgba(0x000000, alpha: 0.40)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(0x111214))
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped master artwork + crisp inner specular rim
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    ctx.draw(masterImage, in: bodyRect)

    // Subtle top emerald specular glint
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    if let topGlint = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0x34D399, alpha: 0.14), rgba(0x34D399, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            topGlint,
            start: CGPoint(x: bodyRect.midX, y: bodyRect.maxY),
            end: CGPoint(x: bodyRect.midX, y: bodyRect.maxY - 96 * s),
            options: []
        )
    }

    // Crisp subtle inner rim
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(0xFFFFFF, alpha: 0.12))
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

try fileManager.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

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
