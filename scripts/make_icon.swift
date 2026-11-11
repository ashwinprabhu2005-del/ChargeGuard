#!/usr/bin/env swift
// Draws the ChargeGuard app icon with CoreGraphics and writes:
//   <resources-dir>/AppIcon.png          1024×1024 master
//   <resources-dir>/AppIcon.icns         built with iconutil from the iconset
//   <work-dir>/AppIcon.iconset/*.png     every size macOS expects (16 … 512@2x)
//
// Usage: swift scripts/make_icon.swift [resources-dir] [work-dir]
//        (defaults: Resources, build/icon)
//
// Design (original): a deep ocean-to-mint rounded square; a pale shield ("guard") holding an
// upright battery whose green fill stops short of the top at a marked charge limit, with a
// lightning bolt crossing the fill. Every size is drawn from vectors (no downscaling), and
// the smallest sizes drop fine details so the silhouette stays crisp.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Colours

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

/// Linear gradients keep their end colours beyond the start/end points, so a clipped shape
/// is always fully painted.
let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

struct IconError: Error, CustomStringConvertible {
    let description: String
}

enum Palette {
    static let backgroundTop = rgb(0x3FE3A6)
    static let backgroundMid = rgb(0x12A38C)
    static let backgroundBottom = rgb(0x0B3E66)
    static let ink = rgb(0x0C3B57)            // battery outline, bolt outline
    static let shieldTop = rgb(0xFFFFFF)
    static let shieldBottom = rgb(0xD7F3EA)
    static let fillTop = rgb(0xB4F25C)
    static let fillBottom = rgb(0x1DB872)
    static let limitMark = rgb(0x0FA5A0)
}

// MARK: - Shapes (1024-point design space, origin bottom-left)

/// macOS-style continuous-corner tile: a superellipse |x|^n + |y|^n = 1, which matches the
/// smooth corner curvature of system icons better than circular arcs.
func tilePath(in rect: CGRect, exponent n: Double = 4.8) -> CGPath {
    let path = CGMutablePath()
    let a = Double(rect.width) / 2, b = Double(rect.height) / 2
    let cx = Double(rect.midX), cy = Double(rect.midY)
    let steps = 720
    for i in 0...steps {
        let t = Double(i) / Double(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

/// Heraldic shield centred on `center`: gently dipped top edge, straight upper sides,
/// curving to a point at the bottom.
func shieldPath(center: CGPoint, width w: CGFloat, height h: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let left = center.x - w / 2, right = center.x + w / 2
    let top = center.y + h / 2, bottom = center.y - h / 2
    let r: CGFloat = w * 0.16
    let shoulder = center.y + h * 0.02
    p.move(to: CGPoint(x: left, y: top - r))
    p.addQuadCurve(to: CGPoint(x: left + r, y: top), control: CGPoint(x: left, y: top))
    // Top edge dips slightly toward the middle.
    p.addCurve(to: CGPoint(x: right - r, y: top),
               control1: CGPoint(x: center.x - w * 0.18, y: top - h * 0.03),
               control2: CGPoint(x: center.x + w * 0.18, y: top - h * 0.03))
    p.addQuadCurve(to: CGPoint(x: right, y: top - r), control: CGPoint(x: right, y: top))
    p.addLine(to: CGPoint(x: right, y: shoulder))
    p.addCurve(to: CGPoint(x: center.x, y: bottom),
               control1: CGPoint(x: right, y: center.y - h * 0.26),
               control2: CGPoint(x: center.x + w * 0.20, y: bottom + h * 0.08))
    p.addCurve(to: CGPoint(x: left, y: shoulder),
               control1: CGPoint(x: center.x - w * 0.20, y: bottom + h * 0.08),
               control2: CGPoint(x: left, y: center.y - h * 0.26))
    p.closeSubpath()
    return p
}

func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Lightning bolt inside `rect` (slanted, two-segment).
func boltPath(in rect: CGRect) -> CGPath {
    let pts: [(CGFloat, CGFloat)] = [
        (0.62, 1.00), (0.10, 0.44), (0.44, 0.44), (0.34, 0.00), (0.90, 0.58), (0.55, 0.58), (0.62, 1.00),
    ]
    let p = CGMutablePath()
    for (i, (x, y)) in pts.enumerated() {
        let point = CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
    }
    p.closeSubpath()
    return p
}

// MARK: - Drawing

/// Draws the icon into `ctx`, which is already scaled so that 1024 units = full size.
/// `pixelSize` lets small renditions simplify details.
func drawIcon(_ ctx: CGContext, pixelSize: Int) {
    let small = pixelSize <= 32
    let tiny = pixelSize <= 16

    // Tile: Apple's grid puts an 824-point body inside the 1024 canvas.
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tile = tilePath(in: tileRect)

    // Soft drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.35))
    ctx.addPath(tile)
    ctx.setFillColor(Palette.backgroundBottom)
    ctx.fillPath()
    ctx.restoreGState()

    // Background gradient + glow.
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0, Palette.backgroundTop), (0.45, Palette.backgroundMid), (1, Palette.backgroundBottom)]),
                           start: CGPoint(x: 330, y: 924), end: CGPoint(x: 700, y: 100), options: extend)
    ctx.drawRadialGradient(gradient([(0, rgb(0xFFFFFF, 0.30)), (1, rgb(0xFFFFFF, 0))]),
                           startCenter: CGPoint(x: 360, y: 860), startRadius: 0,
                           endCenter: CGPoint(x: 360, y: 860), endRadius: 520, options: [])
    // Subtle darkening toward the bottom edge for depth.
    ctx.drawLinearGradient(gradient([(0, rgb(0x000000, 0)), (1, rgb(0x000000, 0.18))]),
                           start: CGPoint(x: 512, y: 420), end: CGPoint(x: 512, y: 100), options: extend)
    ctx.restoreGState()

    // Thin inner rim highlight on the tile.
    if !small {
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        ctx.addPath(tile)
        ctx.setStrokeColor(rgb(0xFFFFFF, 0.22))
        ctx.setLineWidth(6)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Shield.
    let shieldCenter = CGPoint(x: 512, y: 500)
    let shield = shieldPath(center: shieldCenter, width: tiny ? 600 : 540, height: tiny ? 680 : 650)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 34, color: rgb(0x062C40, 0.45))
    ctx.addPath(shield)
    ctx.setFillColor(Palette.shieldBottom)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shield)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0, Palette.shieldTop), (1, Palette.shieldBottom)]),
                           start: CGPoint(x: 512, y: 820), end: CGPoint(x: 512, y: 180), options: extend)
    ctx.restoreGState()
    if !small {
        // Inner bevel line following the shield outline.
        ctx.saveGState()
        let inset = shieldPath(center: CGPoint(x: shieldCenter.x, y: shieldCenter.y + 4), width: 516, height: 592)
        ctx.addPath(inset)
        ctx.setStrokeColor(rgb(0x12A38C, 0.22))
        ctx.setLineWidth(5)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Battery (upright) inside the shield.
    let stroke: CGFloat = tiny ? 40 : (small ? 32 : 26)
    // At 16 px the battery is enlarged so it stays the dominant shape.
    let bodySize = tiny ? CGSize(width: 300, height: 430) : CGSize(width: 224, height: 352)
    let body = CGRect(x: 512 - bodySize.width / 2, y: 476 - bodySize.height / 2, width: bodySize.width, height: bodySize.height)
    let bodyPath = roundedRect(body, radius: 50)
    let cap = CGRect(x: 512 - (tiny ? 60 : 46), y: body.maxY + stroke / 2 - 2, width: tiny ? 120 : 92, height: tiny ? 44 : 34)

    // Fill level: the charge limit (≈80 %).
    let inner = body.insetBy(dx: stroke / 2 + (small ? 10 : 14), dy: stroke / 2 + (small ? 10 : 14))
    let level: CGFloat = 0.8
    let fillRect = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height * level)
    ctx.saveGState()
    ctx.addPath(roundedRect(fillRect, radius: tiny ? 14 : 22))
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0, Palette.fillTop), (1, Palette.fillBottom)]),
                           start: CGPoint(x: 512, y: fillRect.maxY), end: CGPoint(x: 512, y: fillRect.minY), options: extend)
    if !small {
        // Glassy sheen on the left of the fill.
        ctx.drawLinearGradient(gradient([(0, rgb(0xFFFFFF, 0.28)), (0.5, rgb(0xFFFFFF, 0))]),
                               start: CGPoint(x: fillRect.minX, y: 0), end: CGPoint(x: fillRect.maxX, y: 0), options: [])
    }
    ctx.restoreGState()

    // Outline and cap.
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.setStrokeColor(Palette.ink)
    ctx.setLineWidth(stroke)
    ctx.strokePath()
    ctx.addPath(roundedRect(cap, radius: 12))
    ctx.setFillColor(Palette.ink)
    ctx.fillPath()
    ctx.restoreGState()

    // Charge-limit markers: two rounded pointers on either side of the battery, aimed at the
    // top of the fill, like the stops on a gauge. Too fine to read at 32 px and below.
    if !small {
        let markY = fillRect.maxY
        let gap: CGFloat = small ? 14 : 12
        let length: CGFloat = small ? 52 : 44
        let half: CGFloat = small ? 30 : 24
        ctx.saveGState()
        ctx.setFillColor(Palette.limitMark)
        ctx.setStrokeColor(Palette.limitMark)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(10)
        for side in [CGFloat(1), -1] {
            let tip = side > 0 ? body.maxX + stroke / 2 + gap : body.minX - stroke / 2 - gap
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: tip, y: markY))
            tri.addLine(to: CGPoint(x: tip + side * length, y: markY + half))
            tri.addLine(to: CGPoint(x: tip + side * length, y: markY - half))
            tri.closeSubpath()
            ctx.addPath(tri)
            ctx.drawPath(using: .fillStroke)
        }
        ctx.restoreGState()
    }

    // Bolt across the battery (left out at 16 px, where it would only add noise).
    guard !tiny else { return }
    let boltRect = CGRect(x: 512 - 92, y: body.minY + 40, width: 184, height: 270)
    let bolt = boltPath(in: boltRect)
    ctx.saveGState()
    if !small { ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 8, color: rgb(0x0C3B57, 0.35)) }
    ctx.addPath(bolt)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bolt)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(small ? 20 : 12)
    ctx.setStrokeColor(Palette.ink)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Rendering

func render(pixels: Int) throws -> CGImage {
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw IconError(description: "could not create a \(pixels)px bitmap context")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    let scale = CGFloat(pixels) / 1024
    ctx.scaleBy(x: scale, y: scale)
    drawIcon(ctx, pixelSize: pixels)
    guard let image = ctx.makeImage() else { throw IconError(description: "could not render the \(pixels)px icon") }
    return image
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw IconError(description: "cannot create \(url.path)")
    }
    let dpi = 72.0
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw IconError(description: "cannot write \(url.path)")
    }
}

let args = CommandLine.arguments
let fm = FileManager.default
let resourcesDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "Resources", isDirectory: true)
let workDir = URL(fileURLWithPath: args.count > 2 ? args[2] : "build/icon", isDirectory: true)
let iconset = workDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

do {
    try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
    if fm.fileExists(atPath: iconset.path) { try fm.removeItem(at: iconset) }
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

    let master = try render(pixels: 1024)
    try writePNG(master, to: resourcesDir.appendingPathComponent("AppIcon.png"))

    // iconutil naming: icon_<points>x<points>[@2x].png
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try writePNG(try render(pixels: points * scale), to: iconset.appendingPathComponent(name))
        }
    }

    let icns = resourcesDir.appendingPathComponent("AppIcon.icns")
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    task.arguments = ["--convert", "icns", "--output", icns.path, iconset.path]
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        FileHandle.standardError.write(Data("make_icon: iconutil failed (status \(task.terminationStatus))\n".utf8))
        exit(1)
    }
    print("make_icon: wrote \(resourcesDir.path)/AppIcon.png, \(icns.path) and \(iconset.path)")
} catch {
    FileHandle.standardError.write(Data("make_icon: \(error)\n".utf8))
    exit(1)
}
