#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Generates Upsclr's macOS HIG-native AppIcon.icns ("Apple Blue Expand"):
/// exact 824x824 Apple continuous squircle on 1024x1024 canvas, vibrant Apple system blue gradient,
/// and a crisp white 2x2 pixel cluster expanding diagonally into a high-resolution frame.

func continuousSquircle(in rect: CGRect, radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func renderIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: cs,
        bitmapInfo: info
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Exact Apple macOS HIG icon grid: 824x824 centered inside 1024x1024
    let inset = s * (100.0 / 1024.0)
    let bodySize = s - inset * 2.0
    let body = CGRect(x: inset, y: inset, width: bodySize, height: bodySize)
    let cornerRadius = bodySize * 0.225
    let squirclePath = continuousSquircle(in: body, radius: cornerRadius)

    // Subtle macOS Dock elevation shadow
    if size >= 32 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.013),
            blur: s * 0.026,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28)
        )
        ctx.addPath(squirclePath)
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Vibrant Apple system blue gradient squircle
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()
    let bgColors = [
        CGColor(colorSpace: cs, components: [0.19, 0.72, 1.0, 1.0])!,
        CGColor(colorSpace: cs, components: [0.03, 0.48, 0.99, 1.0])!,
        CGColor(colorSpace: cs, components: [0.02, 0.34, 0.88, 1.0])!,
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: body.midX, y: body.maxY),
            end: CGPoint(x: body.midX, y: body.minY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // Architectural pixel-to-sharp expansion glyph
    let markRect = body.insetBy(dx: body.width * 0.19, dy: body.width * 0.19)
    let strokeW = markRect.width * 0.105

    ctx.saveGState()
    if size >= 32 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -body.width * 0.018),
            blur: body.width * 0.038,
            color: CGColor(red: 0.0, green: 0.14, blue: 0.46, alpha: 0.32)
        )
    }

    // Bottom-left 2x2 pixel cluster
    let pixArea = markRect.width * 0.38
    let pixGap = pixArea * 0.14
    let pixSize = (pixArea - pixGap) * 0.5
    let pixAlphas: [[CGFloat]] = [
        [0.95, 0.62],
        [0.62, 0.38],
    ]
    for r in 0..<2 {
        for c in 0..<2 {
            let px = CGRect(
                x: markRect.minX + CGFloat(c) * (pixSize + pixGap),
                y: markRect.minY + CGFloat(r) * (pixSize + pixGap),
                width: pixSize,
                height: pixSize
            )
            ctx.addPath(continuousSquircle(in: px, radius: pixSize * 0.26))
            ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, pixAlphas[r][c]])!)
            ctx.fillPath()
        }
    }

    // Unified top-right frame corner + diagonal expand shaft
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.98])!)
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let cornerLen = markRect.width * 0.44
    let topRightX = markRect.maxX - strokeW * 0.5
    let topRightY = markRect.maxY - strokeW * 0.5
    let startPt = CGPoint(x: markRect.minX + pixArea * 1.12, y: markRect.minY + pixArea * 1.12)
    let endPt = CGPoint(x: topRightX - strokeW * 0.08, y: topRightY - strokeW * 0.08)

    ctx.beginPath()
    ctx.move(to: CGPoint(x: topRightX - cornerLen, y: topRightY))
    ctx.addLine(to: CGPoint(x: topRightX, y: topRightY))
    ctx.addLine(to: CGPoint(x: topRightX, y: topRightY - cornerLen))
    ctx.move(to: startPt)
    ctx.addLine(to: endPt)
    ctx.strokePath()

    // Secondary top-left and bottom-right photographic viewfinder corner ticks
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.44])!)
    let tickLen = markRect.width * 0.17
    let minX = markRect.minX + strokeW * 0.5
    let minY = markRect.minY + strokeW * 0.5

    ctx.beginPath()
    ctx.move(to: CGPoint(x: minX, y: topRightY - tickLen))
    ctx.addLine(to: CGPoint(x: minX, y: topRightY))
    ctx.addLine(to: CGPoint(x: minX + tickLen, y: topRightY))
    ctx.move(to: CGPoint(x: topRightX - tickLen, y: minY))
    ctx.addLine(to: CGPoint(x: topRightX, y: minY))
    ctx.addLine(to: CGPoint(x: topRightX, y: minY + tickLen))
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp subtle inner edge definition
    if size >= 32 {
        let rimW = max(1.0, body.width * 0.0035)
        let rimRect = body.insetBy(dx: rimW * 0.5, dy: rimW * 0.5)
        ctx.saveGState()
        ctx.addPath(continuousSquircle(in: rimRect, radius: max(1, cornerRadius - rimW * 0.5)))
        ctx.setLineWidth(rimW)
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.22])!)
        ctx.strokePath()
        ctx.restoreGState()
    }

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("Failed to create PNG destination")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to write PNG")
    }
}

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let outURL = URL(fileURLWithPath: outPath)
let fm = FileManager.default
let tmpIconset = fm.temporaryDirectory.appendingPathComponent("Upsclr-\(UUID().uuidString).iconset", isDirectory: true)
try fm.createDirectory(at: tmpIconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmpIconset) }

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

for (px, name) in specs {
    try writePNG(renderIcon(size: px), to: tmpIconset.appendingPathComponent(name))
}

try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpIconset.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}
print("Generated \(outURL.path)")
