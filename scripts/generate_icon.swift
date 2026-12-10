import AppKit
import CoreGraphics
import Foundation

// Renders a crisp macOS App Icon (1024x1024 master + full .iconset) for LiveSubtitle
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/AppIcon.iconset"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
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
    ) else { return nil }

    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // Pure flat 3-tone palette (Swiss / macOS Pro minimalism)
    let primaryBlue = NSColor(srgbRed: 0.086, green: 0.443, blue: 0.941, alpha: 1.0).cgColor   // #1671F0
    let secondaryBlue = NSColor(srgbRed: 0.451, green: 0.694, blue: 0.980, alpha: 1.0).cgColor // #73B1FA
    let pureWhite = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0).cgColor

    // 1. Standard macOS squircle background (pure flat, zero gradients/shadows)
    let inset = s * 0.095
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    cg.addPath(squircle)
    cg.setFillColor(primaryBlue)
    cg.fillPath()

    // 2. Centered flat white caption bubble + clean bottom-left speech tail
    let bubbleW = rect.width * 0.68
    let bubbleH = rect.height * 0.46
    let bubbleRect = CGRect(
        x: rect.midX - bubbleW / 2,
        y: rect.midY - bubbleH / 2 + rect.height * 0.035,
        width: bubbleW,
        height: bubbleH
    )
    let bubbleRadius = bubbleH * 0.27
    let bubblePath = CGPath(roundedRect: bubbleRect, cornerWidth: bubbleRadius, cornerHeight: bubbleRadius, transform: nil)

    // Geometric speech tail anchored smoothly to bottom-left of bubble
    let tailPath = CGMutablePath()
    let tailStartX = bubbleRect.minX + bubbleW * 0.17
    let tailEndX = bubbleRect.minX + bubbleW * 0.36
    let tailTipX = bubbleRect.minX + bubbleW * 0.145
    let tailTipY = bubbleRect.minY - bubbleH * 0.23
    let tailBaseY = bubbleRect.minY + bubbleH * 0.04
    tailPath.move(to: CGPoint(x: tailStartX, y: tailBaseY))
    tailPath.addLine(to: CGPoint(x: tailTipX, y: tailTipY))
    tailPath.addLine(to: CGPoint(x: tailEndX, y: tailBaseY))
    tailPath.closeSubpath()

    cg.setFillColor(pureWhite)
    cg.addPath(bubblePath)
    cg.fillPath()

    cg.saveGState()
    cg.setLineJoin(.round)
    cg.setLineWidth(bubbleH * 0.07)
    cg.setStrokeColor(pureWhite)
    cg.addPath(tailPath)
    cg.drawPath(using: .fillStroke)
    cg.restoreGState()

    // 3. Inside bubble: Left = 3 bold live audio wave bars, Right = 2 stacked subtitle lines
    let padX = bubbleW * 0.115
    let barW = bubbleW * 0.068
    let barGap = bubbleW * 0.042
    let barRatios: [CGFloat] = [0.27, 0.49, 0.33]
    let waveStartX = bubbleRect.minX + padX

    cg.setFillColor(primaryBlue)
    for (i, ratio) in barRatios.enumerated() {
        let h = bubbleH * ratio
        let x = waveStartX + CGFloat(i) * (barW + barGap)
        let barRect = CGRect(x: x, y: bubbleRect.midY - h / 2, width: barW, height: h)
        let path = CGPath(roundedRect: barRect, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
        cg.addPath(path)
        cg.fillPath()
    }

    let waveTotalW = CGFloat(barRatios.count) * barW + CGFloat(barRatios.count - 1) * barGap
    let linesStartX = waveStartX + waveTotalW + bubbleW * 0.085
    let linesMaxW = (bubbleRect.maxX - padX) - linesStartX
    let lineH = bubbleH * 0.145
    let lineGap = bubbleH * 0.135

    // Top subtitle line (primary translation)
    let line1Rect = CGRect(
        x: linesStartX,
        y: bubbleRect.midY + lineGap / 2,
        width: linesMaxW,
        height: lineH
    )
    cg.addPath(CGPath(roundedRect: line1Rect, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
    cg.setFillColor(primaryBlue)
    cg.fillPath()

    // Bottom subtitle line (secondary / source line)
    let line2Rect = CGRect(
        x: linesStartX,
        y: bubbleRect.midY - lineGap / 2 - lineH,
        width: linesMaxW * 0.68,
        height: lineH
    )
    cg.addPath(CGPath(roundedRect: line2Rect, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
    cg.setFillColor(secondaryBlue)
    cg.fillPath()

    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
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

for (name, px) in sizes {
    if let data = renderIcon(pixelSize: px) {
        try data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
print("ICONSET_OK: \(outDir)")
